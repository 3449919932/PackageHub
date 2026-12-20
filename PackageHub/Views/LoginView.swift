import SwiftUI

struct LoginView: View {
    @EnvironmentObject var auth: AuthManager
    @State private var clientID: String = UserDefaults.standard.string(forKey: "oauth_client_id") ?? ""
    @State private var copied = false
    @State private var showHelp = false
    @State private var showClientIDEditor = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 50)

                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 64))
                    .foregroundColor(.accentColor)

                Text("PackageHub")
                    .font(.largeTitle.bold())

                Text("个人 GitHub 包管理工具\nRelease 资产 · 越狱源索引 · 下载校验")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                if auth.isLoggingIn, let info = auth.deviceInfo {
                    deviceFlowCard(info)
                } else {
                    Button {
                        Task { await auth.startDeviceFlow() }
                    } label: {
                        Label("通过 GitHub 登录", systemImage: "person.crop.circle.badge.checkmark")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!AppConfig.isClientIDConfigured || auth.isLoggingIn)
                    .padding(.horizontal, 32)

                    if !AppConfig.isClientIDConfigured || showClientIDEditor {
                        clientIDConfigCard
                    }
                }

                if let err = auth.loginError {
                    Text(err)
                        .font(.footnote)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)

                    if AppConfig.isClientIDConfigured && !showClientIDEditor {
                        Button {
                            withAnimation { showClientIDEditor = true }
                        } label: {
                            Label("检查 / 重置 OAuth Client ID", systemImage: "key")
                                .font(.footnote)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Button {
                    showHelp = true
                } label: {
                    Label("使用说明", systemImage: "questionmark.circle")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .padding(.top, 8)

                Spacer(minLength: 30)
            }
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showHelp) {
            UsageHelpView()
        }
    }

    private func deviceFlowCard(_ info: DeviceCodeInfo) -> some View {
        VStack(spacing: 12) {
            Text("在浏览器中打开验证页，并输入下面的验证码：")
                .font(.subheadline)

            Text(info.userCode)
                .font(.system(size: 34, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
                .padding(.vertical, 6)
                .padding(.horizontal, 16)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(10)

            Button {
                UIPasteboard.general.string = info.userCode
                copied = true
                if let url = URL(string: info.verificationUri) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label(copied ? "已复制，去浏览器输入" : "复制验证码并打开 GitHub", systemImage: "safari")
            }
            .buttonStyle(.borderedProminent)

            HStack(spacing: 6) {
                ProgressView()
                Text("等待授权…").font(.footnote).foregroundColor(.secondary)
            }

            Button("取消登录") { auth.cancelLogin() }
                .font(.footnote)
        }
        .padding(16)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(14)
        .padding(.horizontal, 20)
    }

    private func maskedClientID(_ id: String) -> String {
        guard id.count > 10 else { return id }
        return "\(id.prefix(6))…\(id.suffix(4))"
    }

    private var clientIDConfigCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("首次使用需填写 OAuth App Client ID")
                .font(.footnote.bold())

            TextField("GitHub OAuth Client ID", text: $clientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .textFieldStyle(.roundedBorder)

            Text("当前生效：\(maskedClientID(AppConfig.gitHubClientID))")
                .font(.caption2)
                .foregroundColor(.secondary)

            Text("在 github.com/settings/developers 新建 OAuth App，勾选 Enable Device Flow，把 Client ID 填到这里（只保存在本机）。留空则使用内置默认值。")
                .font(.caption2)
                .foregroundColor(.secondary)

            if !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("恢复默认 Client ID") {
                    clientID = ""
                    UserDefaults.standard.removeObject(forKey: "oauth_client_id")
                    auth.loginError = nil
                }
                .font(.caption)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
        .padding(.horizontal, 20)
        .onChange(of: clientID) { newValue in
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "oauth_client_id")
        }
    }
}

// MARK: - 使用说明

struct UsageHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    helpSection(title: "这个 App 能做什么", icon: "shippingbox.fill", lines: [
                        "浏览你 GitHub 仓库里的 Release，下载其中的 .deb / .ipa，支持 SHA256 校验、分享到 Sileo、唤起 TrollStore 安装。",
                        "添加任意越狱软件源（Packages 索引），按包名分组浏览、搜索、下载包。",
                        "如果源对应的是你自己的 GitHub 仓库，还可以在 App 里直接上传 / 删除包，提交后由仓库的 Actions 自动重建索引。"
                    ])

                    helpSection(title: "首次使用：登录 GitHub", icon: "person.crop.circle", lines: [
                        "点「通过 GitHub 登录」，复制验证码并在浏览器打开 GitHub 授权页，输入验证码后点 Authorize。",
                        "如果提示未配置 Client ID：去 github.com/settings/developers → New OAuth App，随便填名称和主页，Authorization callback URL 填任意 https 地址，勾选 Enable Device Flow 保存。",
                        "把生成的 Client ID 填到登录页或「设置 → 开发者 → OAuth Client ID」，再回来登录即可（只保存在本机）。"
                    ])

                    helpSection(title: "下载与安装", icon: "arrow.down.circle", lines: [
                        "「项目」页顶部可搜索、按 全部/私有/公开 筛选自己的仓库，点进仓库就能看到 Release 资产，点下载。",
                        "ipa：下载后会自动唤起 TrollStore 安装（需在 TrollStore 设置里打开 URL Scheme Enabled）；未签名 IPA 需要 TrollStore 这类工具。",
                        "deb：下载后可分享到 Sileo / Zebra，或点「分享到 Sileo」交给越狱源安装。",
                        "下载过的文件都在「设置 → 已下载文件」里，可搜索、左滑删除单个、底部一键删除全部。"
                    ])

                    helpSection(title: "软件源与「源管理」", icon: "tray.full", lines: [
                        "「软件源」页右上角 + 添加源地址，例如 https://用户名.github.io 。",
                        "包按包名分组，顶部可搜索包名 / 版本 / 架构 / 描述。",
                        "上传 / 删除包需要满足：① 源地址是 用户名.github.io 或 github.com/用户名/仓库；② 当前登录账号正是该仓库 owner；③ 仓库沿用 debs/ 存包 + Actions 在 debs/** 变动时自动重建 Packages 的结构。",
                        "满足后源详情页会出现「源管理」：可上传 .deb（≤ 50 MB，同名会询问是否覆盖）；左滑或长按某个包可从源中删除。提交后等 Actions 重建索引，约 1 分钟自动刷新。"
                    ])

                    helpSection(title: "网盘（自由上传）", icon: "externaldrive.fill", lines: [
                        "「网盘」页可以把任意文件（zip / ipa / apk / deb / 图片……）上传到你自己某个仓库的 Release（tag：netdisk）里，当私人网盘用。",
                        "首次可点「新建私有仓库当网盘」自动建一个，也可以选已有仓库；单文件最大 2 GB，同名文件会问是否覆盖。",
                        "上传后可在 App 里下载、分享，ipa 还能走 TrollStore 安装；左滑或菜单里可删除 GitHub 上的文件。"
                    ])

                    helpSection(title: "别人也能用吗？", icon: "person.2", lines: [
                        "可以。App 不绑定账号，换自己的 GitHub 账号登录后就只看到自己的仓库。",
                        "想完全独立，可在「设置 → 开发者」填自己的 OAuth App Client ID（记得勾选 Enable Device Flow）。",
                        "源管理同样通用：只要对方有自己的 GitHub Pages 源仓库（debs/ + 重建索引 workflow），用 owner 账号登录即可上传 / 删除。"
                    ])

                    VStack(alignment: .leading, spacing: 6) {
                        Label("注意", systemImage: "exclamationmark.triangle")
                            .font(.footnote.bold())
                            .foregroundColor(.orange)
                        Text("本 App 只做浏览 / 下载 / 校验 / 分享外跳，不做静默安装；删除 GitHub 资产或源里的包会立即影响远端，操作前都有二次确认。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(12)
                }
                .padding(16)
            }
            .navigationTitle("使用说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private func helpSection(title: String, icon: String, lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.bold())
            ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                HStack(alignment: .top, spacing: 6) {
                    Text("\(idx + 1).")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 16, alignment: .trailing)
                    Text(line)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }
}
