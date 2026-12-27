import SwiftUI

struct LoginView: View {
    @EnvironmentObject var auth: AuthManager
    @State private var clientID: String = UserDefaults.standard.string(forKey: "oauth_client_id") ?? ""
    @State private var copied = false
    @State private var linkCopied = false
    @State private var showHelp = false
    @State private var showClientIDEditor = false
    @State private var showScopeConfirm = false

    var body: some View {
        ZStack {
            GlassBackdrop()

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
                        showScopeConfirm = true
                    } label: {
                        Label("通过 GitHub 登录", systemImage: "person.crop.circle.badge.checkmark")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!AppConfig.isClientIDConfigured || auth.isLoggingIn)
                    .padding(.horizontal, 32)

                    Text("将申请权限：\(AppConfig.oauthScopesDisplay)（可读写并删除你的 GitHub 仓库、修改 workflow）；登录前会再次确认。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)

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
        }
        .sheet(isPresented: $showHelp) {
            UsageHelpView()
        }
        .alert("授权范围确认", isPresented: $showScopeConfirm) {
            Button("继续登录") {
                Task { await auth.startDeviceFlow() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("PackageHub 将向 GitHub 申请较宽的权限：\(AppConfig.oauthScopesDisplay)。\n• repo：读取/管理你的仓库与 Release 资产\n• workflow：上传/更新 GitHub Actions 工作流\n• delete_repo：删除整个仓库\n这些权限可删除你的仓库内容，请仅在信任本机环境时继续。")
        }
    }

    private func deviceFlowCard(_ info: DeviceCodeInfo) -> some View {
        VStack(spacing: 12) {
            Text("用本机或其他设备的浏览器打开验证页，并输入下面的验证码：")
                .font(.subheadline)
                .multilineTextAlignment(.center)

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

            if let url = URL(string: info.verificationUri) {
                VStack(spacing: 8) {
                    Link(destination: url) {
                        Label(info.verificationUri.replacingOccurrences(of: "https://", with: ""), systemImage: "link")
                            .font(.footnote)
                            .foregroundColor(.accentColor)
                    }
                    Button {
                        UIPasteboard.general.string = url.absoluteString
                        linkCopied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            linkCopied = false
                        }
                    } label: {
                        Label(linkCopied ? "授权链接已复制，可在其他设备打开" : "复制授权链接（用其他设备打开）", systemImage: "doc.on.doc")
                            .font(.footnote)
                    }
                    Text("手机不方便时，把验证码和链接发到电脑 / 另一台设备打开即可授权。")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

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
                        "管理自己的 GitHub 项目：新建 / 删除项目、编辑描述与 README、新建 Release 并上传附件、上传源码 zip 自动解压提交。",
                        "发现开源项目：在首页打开别人分享的 GitHub 链接或搜索关键词，浏览源码文件、README 和 Release 包。",
                        "添加任意越狱软件源（Packages 索引），按包名分组浏览、搜索、下载包；如果源是自己仓库，还能在 App 里上传 / 删除 deb。",
                        "网盘：把任意文件（zip / ipa / apk / 图片……）上传到 GitHub Release 当私人网盘，支持分类、多选上传 / 下载 / 删除和缩略图预览。"
                    ])

                    helpSection(title: "首次使用：登录 GitHub", icon: "person.crop.circle", lines: [
                        "点「通过 GitHub 登录」，复制验证码并在浏览器打开授权页，输入验证码后点 Authorize。",
                        "验证码卡片上有授权链接 github.com/login/device，可以点「复制授权链接」发到电脑或另一台设备打开，再输入验证码完成授权。",
                        "登录需要授予 repo、workflow、delete_repo 权限（源码 zip 自动解压和删除项目要用）；旧登录如提示权限不足，退出登录重新登录即可。",
                        "如果提示未配置 Client ID：去 github.com/settings/developers → New OAuth App，随便填名称和主页，Authorization callback URL 填任意 https 地址，勾选 Enable Device Flow 保存。",
                        "把生成的 Client ID 填到登录页或「设置 → 开发者 → OAuth Client ID」即可（只保存在本机，留空用内置默认）。",
                        "如果报 HTTP 404：多半是本机保存的自定义 Client ID 失效，App 会自动回退内置 Client ID 重试；也可以在登录失败页点「检查 / 重置 OAuth Client ID」，或在设置里「恢复默认 Client ID」。"
                    ])

                    helpSection(title: "下载与安装", icon: "arrow.down.circle", lines: [
                        "「项目」页顶部可搜索、按 全部/私有/公开 筛选自己的仓库，点进仓库就能看到 Release 资产，点下载。",
                        "ipa：下载完成并通过 SHA256 校验后自动弹出系统分享面板，选择 TrollStore 安装；校验不匹配、缺少摘要或失败时不会自动弹出。",
                        "deb：下载后可分享到 Sileo / Zebra，或点「分享到 Sileo」交给越狱源安装。",
                        "下载过的文件都在「设置 → 已下载文件」里，可搜索、左滑删除单个、底部一键删除全部。"
                    ])

                    helpSection(title: "GitHub 项目管理", icon: "wrench.and.screwdriver.fill", lines: [
                        "新建项目：在「项目」首页右上角点 +，填项目名称、描述和是否私有，创建后会自动初始化 README。",
                        "项目详情页的「项目管理」区块可以：编辑项目描述、编辑 README、删除项目（删除有确认弹窗 + 设备锁屏密码/Face ID 二次鉴权，需要 delete_repo 权限）。",
                        "新建 Release：填标签（tag）、标题、更新说明，可选择预发布；支持一次选择多个附件（ipa / deb / zip 等），逐个上传并显示进度。",
                        "上传源码 zip（≤ 50 MB）：App 会先按文件属性校验大小，再边读边编码流式上传到仓库的 source_upload/ 目录，并通过 GitHub Actions 自动解压、提交到默认分支；第一次会自动创建 .github/workflows/source-unzip.yml。压缩包里的 .github、.git、source_upload 会被忽略，只有一层顶层文件夹时会自动剥离。",
                        "上传后 App 会等待 Actions 跑完（每 5 秒检查一次），完成或失败都会提示；上传源码 zip 需要 workflow 权限。",
                        "如果提示权限不足（403 / workflow / delete_repo），到「设置」退出登录后再重新登录授权即可。"
                    ])

                    helpSection(title: "发现开源项目（首页入口）", icon: "globe", lines: [
                        "在「项目」首页顶部点「发现开源项目」，搜索框里可以直接粘贴别人分享的 GitHub 链接（如 github.com/owner/repo，或 owner/repo），下面会出现打开入口，点一下就能进项目页。",
                        "也可以输入关键词（如 TrollStore、theos、Sileo）搜索公开仓库，结果会显示星标数、语言和更新时间，支持加载更多。",
                        "项目页里可以浏览源码目录、查看文本文件和 README；Release 区块能看到所有版本的附件，支持下载、校验 SHA256、分享、复制直链或在浏览器打开。",
                        "源码浏览走 GitHub API，仓库文件特别多时可能只加载一部分；二进制文件或超大文件不在 App 内预览，可点右上角去 GitHub 网页查看。"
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

                    helpSection(title: "日志与设置", icon: "doc.text.magnifyingglass", lines: [
                        "「设置 → 日志」可以打开或关闭「记录运行日志」：关闭后不再写入新日志，已有日志仍可查看和导出。",
                        "日志页右上角可以导出 app.log（自动打码 Token 等敏感信息）；「设置 → 已下载文件」可搜索、左滑删除或一键清除本地下载。"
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
