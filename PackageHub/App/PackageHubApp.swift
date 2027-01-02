import SwiftUI
import Foundation
import UIKit
import LocalAuthentication

@main
struct PackageHubApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var auth = AuthManager()
    @StateObject private var settings = AppSettings()
    @StateObject private var rateLimit = RateLimitCenter.shared
    @StateObject private var update = AppUpdateChecker()

    init() {
        // Keychain 条目在卸载重装后仍会残留：首次启动时清一次，避免旧令牌被继续使用。
        let ud = UserDefaults.standard
        if !ud.bool(forKey: "packagehub_launched_before") {
            KeychainStore.deleteToken()
            ud.set(true, forKey: "packagehub_launched_before")
        }
        _ = DownloadManager.shared
        // 启动时重连后台上传会话，处理上次进程退出后仍在后台完成的 Release 上传任务。
        _ = BackgroundReleaseUploader.shared

        // Apple 支持风格：不透明系统 Tab / 导航栏，保持干净、耐看的系统外观。
        let titleColor = UIColor.label
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = .systemBackground
        tabAppearance.shadowColor = .separator
        UITabBar.appearance().standardAppearance = tabAppearance
        if #available(iOS 15.0, *) {
            UITabBar.appearance().scrollEdgeAppearance = tabAppearance
        }

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = .systemBackground
        navAppearance.shadowColor = .separator
        navAppearance.titleTextAttributes = [.foregroundColor: titleColor]
        navAppearance.largeTitleTextAttributes = [.foregroundColor: titleColor]
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
        UINavigationBar.appearance().compactAppearance = navAppearance

        UITableView.appearance().backgroundColor = .clear

        LogStore.shared.info("PackageHub 启动 v\(Bundle.main.shortVersion)")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(auth)
                .environmentObject(settings)
                .environmentObject(rateLimit)
                .environmentObject(update)
        }
    }
}

/// 承接应用被后台唤醒时的 URLSession 事件（网盘后台上传完成），把系统 completionHandler 交给上传器。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        BackgroundReleaseUploader.shared.handleBackgroundEvents(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }
}

extension Bundle {
    var shortVersion: String {
        (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }

    var buildNumber: String {
        (infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }

    var buildTime: Date? {
        guard let value = infoDictionary?["PackageHubBuildTime"] as? String else { return nil }
        return ISO8601DateFormatter().date(from: value)
    }
}

/// 除普通外链外，PackageHub 支持 packagehub://repo/<owner>/<repo> 深链：
/// 越狱插件或系统分享入口把 GitHub 仓库地址转成深链后，App 直接弹出开源项目详情页。
struct DeepLinkTarget: Identifiable, Equatable {
    let owner: String
    let repo: String
    var id: String { "\(owner)/\(repo)" }
}

final class DeepLinkCenter: ObservableObject {
    static let shared = DeepLinkCenter()

    @Published var target: DeepLinkTarget?

    private init() {}

    @discardableResult
    func handle(_ url: URL) -> Bool {
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            guard let ref = Self.githubRootRepoRef(from: url) else { return false }
            publish(ref)
            return true
        }
        guard url.scheme?.lowercased() == "packagehub" else { return false }

        var parsed: GitHubRepoRef?
        let host = url.host?.lowercased() ?? ""
        if host == "repo" {
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if parts.count >= 2 {
                let owner = parts[0]
                var name = parts[1]
                if name.lowercased().hasSuffix(".git") {
                    name = String(name.dropLast(4))
                }
                parsed = parseGitHubRepoLink("\(owner)/\(name)")
            }
        } else if host == "open",
                  let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let raw = comps.queryItems?.first(where: { $0.name == "url" })?.value {
            parsed = parseGitHubRepoLink(raw)
        }

        guard let ref = parsed else {
            LogStore.shared.error("无效的深链: \(url.absoluteString)")
            return false
        }
        publish(ref)
        return true
    }

    private func publish(_ ref: GitHubRepoRef) {
        let target = DeepLinkTarget(owner: ref.owner, repo: ref.repo)
        DispatchQueue.main.async { [weak self] in
            self?.target = target
            LogStore.shared.info("深链打开项目: \(ref.fullName)")
        }
    }

    /// 只把 GitHub 仓库根链接（github.com/<owner>/<repo>）识别为站内项目页；
    /// 带 /releases、/issues、/tree 等子路径的链接继续交给系统浏览器。
    static func githubRootRepoRef(from url: URL) -> GitHubRepoRef? {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = comps.host?.lowercased(),
              host == "github.com" || host == "www.github.com" else { return nil }
        let parts = comps.path.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        let reserved: Set<String> = [
            "settings", "marketplace", "explore", "notifications", "topics", "trending",
            "login", "signup", "orgs", "users", "pulls", "issues", "search", "enterprise",
            "sponsors", "features", "about", "pricing", "security", "codespaces",
            "collections", "events", "apps", "new", "organizations", "account"
        ]
        guard !reserved.contains(parts[0].lowercased()) else { return nil }
        return parseGitHubRepoLink("\(parts[0])/\(parts[1])")
    }

    func clear() {
        target = nil
    }
}

struct RootView: View {
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var deepLink = DeepLinkCenter.shared

    @State private var locked = false
    @State private var didCompleteInitialLockCheck = false
    /// 应用非活跃（切到多任务界面、控制中心、进入后台前）时盖住界面内容，避免系统快照泄露。
    @State private var privacyShieldVisible = false

    var body: some View {
        ZStack {
            Group {
                if auth.isRestoring {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在检查登录状态…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                } else if auth.isLoggedIn {
                    MainTabView()
                } else {
                    LoginView()
                }
            }

            if settings.appLockEnabled && locked && auth.isLoggedIn {
                AppLockView {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        locked = false
                        privacyShieldVisible = false
                    }
                }
                .transition(.opacity)
                .zIndex(999)
            } else if settings.appLockEnabled && auth.isLoggedIn && privacyShieldVisible {
                PrivacyShieldView()
                    .transition(.opacity)
                    .zIndex(998)
            }
        }
        .preferredColorScheme(settings.appearanceMode.colorScheme)
        .accentColor(GlassTheme.accent)
        .task { await auth.restoreSession() }
        .onAppear {
            if scenePhase != .active, settings.appLockEnabled, auth.isLoggedIn {
                privacyShieldVisible = true
            }
            if !auth.isRestoring && !didCompleteInitialLockCheck {
                didCompleteInitialLockCheck = true
                if settings.appLockEnabled && auth.isLoggedIn { locked = true }
            }
        }
        .onChange(of: auth.isRestoring) { restoring in
            guard !restoring, !didCompleteInitialLockCheck else { return }
            didCompleteInitialLockCheck = true
            if settings.appLockEnabled && auth.isLoggedIn { locked = true }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                privacyShieldVisible = false
                DownloadManager.shared.resumeDownloadsAfterForeground()
            case .inactive:
                // 控制中心、多任务卡片、系统权限弹窗等瞬间先盖住内容；此时不强制上锁。
                if settings.appLockEnabled && auth.isLoggedIn {
                    privacyShieldVisible = true
                }
            case .background:
                DownloadManager.shared.pauseAllActiveDownloadsForBackground()
                if settings.appLockEnabled && auth.isLoggedIn {
                    privacyShieldVisible = true
                    locked = true
                }
            @unknown default:
                break
            }
        }
        .onChange(of: settings.appLockEnabled) { enabled in
            if !enabled {
                locked = false
                privacyShieldVisible = false
            } else if auth.isLoggedIn && scenePhase != .active {
                privacyShieldVisible = true
            }
        }
        .onChange(of: auth.isLoggedIn) { loggedIn in
            if !loggedIn {
                locked = false
                privacyShieldVisible = false
            }
        }
        .onOpenURL { url in
            _ = deepLink.handle(url)
        }
        .fullScreenCover(item: Binding(
            get: { auth.isLoggedIn && !locked ? deepLink.target : nil },
            set: { if $0 == nil { deepLink.clear() } }
        )) { target in
            NavigationView {
                PublicRepoDetailView(owner: target.owner, repoName: target.repo)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("关闭") { deepLink.clear() }
                        }
                    }
            }
            .navigationViewStyle(StackNavigationViewStyle())
        }
    }
}

/// 隐私遮罩：不含任何用户内容，纯系统背景色 + 锁图标，阻止系统应用切换器快照拍到界面。
struct PrivacyShieldView: View {
    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 14) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundColor(GlassTheme.accent)
                Text("PackageHub")
                    .font(.headline)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 应用锁验证

enum AppLockAuth {
    static func canAuthenticate() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    static func authenticate(reason: String, completion: @escaping (Bool, String?) -> Void) {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        context.localizedFallbackTitle = "使用密码"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            let msg = "设备未设置锁屏密码，无法使用应用锁。请先在系统设置里设置面容/触控 ID 和密码。"
            DispatchQueue.main.async { completion(false, msg) }
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, authError in
            DispatchQueue.main.async {
                if success {
                    completion(true, nil)
                } else {
                    let ns = authError as NSError?
                    if ns?.code == LAError.userCancel.rawValue || ns?.code == LAError.appCancel.rawValue {
                        completion(false, nil)
                    } else {
                        completion(false, "验证未通过，请重试")
                    }
                }
            }
        }
    }

    /// 异步包装：用于删除仓库、修改仓库可见性等高风险操作前的本地二次鉴权。
    static func authenticateAsync(reason: String) async -> (Bool, String?) {
        await withCheckedContinuation { continuation in
            authenticate(reason: reason) { success, message in
                continuation.resume(returning: (success, message))
            }
        }
    }
}

struct AppLockView: View {
    var onUnlocked: () -> Void

    @State private var authenticating = false
    @State private var message: String?
    @State private var didAutoPrompt = false

    var body: some View {
        ZStack {
            GlassBackdrop()

            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(GlassTheme.accent.opacity(0.16))
                        .frame(width: 88, height: 88)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundColor(GlassTheme.accent)
                }
                Text("PackageHub 已锁定")
                    .font(.title3.weight(.bold))
                Text("使用 Face ID / 触控 ID 或锁屏密码解锁")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                if let message = message {
                    Text(message)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                }

                Button {
                    authenticate()
                } label: {
                    HStack(spacing: 8) {
                        if authenticating {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "faceid")
                        }
                        Text(authenticating ? "正在验证…" : "解锁")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: 220)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(GlassTheme.accent)
                    )
                }
                .disabled(authenticating)
                .padding(.top, 4)
            }
            .padding(28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear {
            guard !didAutoPrompt else { return }
            didAutoPrompt = true
            authenticate()
        }
    }

    private func authenticate() {
        guard !authenticating else { return }
        authenticating = true
        message = nil
        AppLockAuth.authenticate(reason: "解锁 PackageHub") { success, errorMessage in
            authenticating = false
            if success {
                onUnlocked()
            } else if let errorMessage = errorMessage {
                message = errorMessage
            }
        }
    }
}

struct MainTabView: View {
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var update: AppUpdateChecker
    @ObservedObject var dm = DownloadManager.shared
    @State private var shareItem: ShareSheetItem?
    @State private var completionAlert: String?
    @State private var processingCompletion = false

    var body: some View {
        TabView {
            RepoListView()
                .tabItem { Label("项目", systemImage: "shippingbox") }
            SourceListView()
                .tabItem { Label("软件源", systemImage: "tray.full") }
            NetdiskView()
                .tabItem { Label("网盘", systemImage: "externaldrive.fill") }
            SettingsView()
                .tabItem { Label("设置", systemImage: "gear") }
                .badge(update.hasUpdate ? 1 : 0)
        }
        .preferredColorScheme(settings.appearanceMode.colorScheme)
        .accentColor(GlassTheme.accent)
        .sheet(item: $shareItem, onDismiss: { processNextCompletion() }) { item in
            ShareSheet(items: [item.url])
        }
        .alert("下载校验提示", isPresented: Binding(
            get: { completionAlert != nil },
            set: { if !$0 { completionAlert = nil } }
        )) {
            Button("知道了") {
                completionAlert = nil
                processNextCompletion()
            }
        } message: {
            Text(completionAlert ?? "")
        }
        .task { await update.check(token: auth.token) }
        .onAppear { processNextCompletion() }
        .onChange(of: dm.completionQueue.count) { _ in
            processNextCompletion()
        }
    }

    /// 逐个消费有界完成队列：自动安装/分享前必须等待 SHA256 校验通过。
    /// 校验不匹配、缺少期望摘要或校验失败时绝不弹出分享面板，只提示用户并阻断自动流程。
    @MainActor
    private func processNextCompletion() {
        guard !processingCompletion, shareItem == nil, completionAlert == nil else { return }
        guard let event = dm.completionQueue.first else { return }

        // 不再走 apple-magnifier://（可能被系统放大镜或 TrollStore 持久化助手接管），
        // 直接分享本地文件，在分享面板里选 TrollStore / Sileo。
        let wantsAuto: Bool
        switch event.kind {
        case .ipa: wantsAuto = settings.autoOpenIPA
        case .deb: wantsAuto = settings.autoShareDeb
        case .other: wantsAuto = false
        }

        if !wantsAuto {
            dm.consumeCompletion(id: event.id)
            if settings.autoVerify {
                let key = event.key
                let expected = event.expectedSHA256
                Task { _ = await dm.verifyResult(key: key, expected: expected) }
            }
            processNextCompletion()
            return
        }

        processingCompletion = true
        let key = event.key
        let expected = event.expectedSHA256
        Task { @MainActor in
            // 自动安装/自动分享是强制校验门禁：即使关闭 autoVerify 也不会绕过。
            let state = await dm.verifyResult(key: key, expected: expected)
            processingCompletion = false
            dm.consumeCompletion(id: event.id)
            switch state {
            case .verified:
                shareItem = ShareSheetItem(url: event.localURL)
                if event.kind == .ipa {
                    LogStore.shared.info("下载校验通过，已弹出分享面板交给 TrollStore 安装: \(event.localURL.lastPathComponent)")
                } else if event.kind == .deb {
                    LogStore.shared.info("下载校验通过，已弹出分享面板交给 Sileo/系统分享: \(event.localURL.lastPathComponent)")
                }
            case .mismatch(let exp, let actual):
                completionAlert = "文件已下载，但 SHA256 校验不匹配（期望 \(Fmt.shortHash(exp))，实际 \(Fmt.shortHash(actual))）。已取消自动安装/分享；请在文件列表中核对后手动处理。"
                LogStore.shared.error("阻断自动安装/分享：SHA256 不匹配 [\(key)]")
            case .hashed:
                completionAlert = "文件已下载，但来源没有提供期望 SHA256，无法确认完整性。已取消自动安装/分享；可在对应列表或「设置 → 已下载文件」中手动确认分享。"
                LogStore.shared.error("阻断自动安装/分享：缺少期望 SHA256 [\(key)]")
            case .failed(let message):
                completionAlert = "文件已下载，但 SHA256 校验失败：\(message)。已取消自动安装/分享。"
                LogStore.shared.error("阻断自动安装/分享：校验失败 [\(key)] \(message)")
            }
        }
    }
}
