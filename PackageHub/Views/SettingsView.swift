import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var rateLimit: RateLimitCenter

    @State private var showLogoutConfirm = false
    @State private var showClearConfirm = false
    @State private var cacheBytes: Int64 = 0
    @State private var clientID: String = UserDefaults.standard.string(forKey: "oauth_client_id") ?? ""

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("GitHub 账号")) {
                    HStack {
                        Image(systemName: "person.crop.circle.fill")
                            .foregroundColor(.accentColor)
                            .font(.title2)
                        VStack(alignment: .leading) {
                            Text(auth.user?.login ?? "已登录").font(.headline)
                            if let n = auth.user?.name, !n.isEmpty {
                                Text(n).font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    Button("退出登录", role: .destructive) { showLogoutConfirm = true }
                }

                Section(header: Text("API 与缓存")) {
                    Toggle("显示 API 剩余配额", isOn: $settings.showRateLimit)
                    if settings.showRateLimit, let info = rateLimit.info {
                        HStack {
                            Text("剩余 \(info.remaining) / \(info.limit)")
                            Spacer()
                            Text("重置于 \(Fmt.dateTime(info.reset))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .font(.footnote)
                    }
                    Picker("元数据缓存过期时间", selection: $settings.cacheTTLMinutes) {
                        ForEach([10, 30, 60, 120, 360], id: \.self) { minutes in
                            Text(ttlLabel(minutes)).tag(minutes)
                        }
                    }
                }

                Section(
                    header: Text("下载行为"),
                    footer: Text("ipa 优先走 TrollStore 的 apple-magnifier:// URL Scheme（需在 TrollStore 设置里打开 URL Scheme Enabled）；私有仓没有直链时会回退到分享面板。")
                ) {
                    Toggle("下载后自动校验 SHA256", isOn: $settings.autoVerify)
                    Toggle("ipa 下载后唤起 TrollStore", isOn: $settings.autoOpenIPA)
                    Toggle("deb 下载后分享 Sileo", isOn: $settings.autoShareDeb)
                }

                Section(header: Text("本地存储")) {
                    HStack {
                        Text("已下载文件")
                        Spacer()
                        Text(Fmt.bytes(cacheBytes)).foregroundColor(.secondary)
                    }
                    Button("刷新占用") { cacheBytes = CacheStore.shared.downloadsSize }
                    Button("清除已下载文件", role: .destructive) { showClearConfirm = true }
                        .disabled(cacheBytes == 0)
                }

                Section(header: Text("开发者")) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("OAuth Client ID").font(.footnote)
                        TextField("OAuth App Client ID", text: $clientID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        Text("当前生效：\(AppConfig.isClientIDConfigured ? "已配置" : "未配置")")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Section(header: Text("其他")) {
                    NavigationLink(destination: LogView()) {
                        Label("日志查看 / 导出", systemImage: "doc.text.magnifyingglass")
                    }
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("\(Bundle.main.shortVersion) (\(Bundle.main.buildNumber))").foregroundColor(.secondary)
                    }
                    HStack {
                        Text("说明")
                        Spacer()
                        Text("个人自用 · 不做静默安装")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
            .onAppear { cacheBytes = CacheStore.shared.downloadsSize }
            .onChange(of: clientID) { newValue in
                UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth_client_id")
            }
            .confirmationDialog("确定退出登录？", isPresented: $showLogoutConfirm, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) { auth.logout() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("会删除 Keychain 里的令牌并清空元数据缓存")
            }
            .confirmationDialog("确定清除全部已下载文件？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清除", role: .destructive) {
                    CacheStore.shared.clearDownloads()
                    DownloadManager.shared.resetAfterClearingDownloads()
                    cacheBytes = 0
                }
                Button("取消", role: .cancel) {}
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func ttlLabel(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时"
    }
}

struct LogView: View {
    @ObservedObject var store = LogStore.shared
    @State private var shareItem: ShareSheetItem?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(store.lines.indices, id: \.self) { index in
                    Text(store.lines[index])
                        .font(.system(size: 10, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(8)
        }
        .navigationTitle("日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    shareItem = ShareSheetItem(url: LogStore.shared.exportURL)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
    }
}
