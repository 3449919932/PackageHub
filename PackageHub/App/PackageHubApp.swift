import SwiftUI
import Foundation
import UIKit
import LocalAuthentication

@main
struct PackageHubApp: App {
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

        // 玻璃外观：半透明 Tab / 导航栏（随深浅色自动适配）+ iOS 15 列表透明背景
        let barTint = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.black.withAlphaComponent(0.22)
                : UIColor.white.withAlphaComponent(0.55)
        }
        let titleColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.white : UIColor.black.withAlphaComponent(0.86)
        }
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithTransparentBackground()
        tabAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        tabAppearance.backgroundColor = barTint
        UITabBar.appearance().standardAppearance = tabAppearance
        if #available(iOS 15.0, *) {
            UITabBar.appearance().scrollEdgeAppearance = tabAppearance
        }

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithTransparentBackground()
        navAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        navAppearance.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.black.withAlphaComponent(0.10)
                : UIColor.white.withAlphaComponent(0.42)
        }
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

struct RootView: View {
    @EnvironmentObject var auth: AuthManager
    @EnvironmentObject var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase

    @State private var locked = false
    @State private var didCompleteInitialLockCheck = false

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
                    withAnimation(.easeInOut(duration: 0.2)) { locked = false }
                }
                .transition(.opacity)
                .zIndex(999)
            }
        }
        .preferredColorScheme(settings.appearanceMode.colorScheme)
        .accentColor(GlassTheme.accent)
        .task { await auth.restoreSession() }
        .onAppear {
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
            // 从后台回来重新上锁；Face ID 弹窗只触发 inactive，不会反复上锁。
            if phase == .background, settings.appLockEnabled, auth.isLoggedIn {
                locked = true
            }
        }
        .onChange(of: settings.appLockEnabled) { enabled in
            if !enabled { locked = false }
        }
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
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .task { await update.check(token: auth.token) }
        .onChange(of: dm.completion?.id) { _ in
            guard let event = dm.completion else { return }
            handleCompletion(event)
        }
    }

    private func handleCompletion(_ event: DownloadCompletion) {
        if settings.autoVerify {
            dm.verify(key: event.key, expected: event.expectedSHA256)
        }
        if event.kind == .ipa {
            guard settings.autoOpenIPA else { return }
            if let remote = event.trollStoreURL, let tsURL = SchemeHandler.trollStoreInstallURL(for: remote) {
                SchemeHandler.open(tsURL)
                LogStore.shared.info("已尝试通过 apple-magnifier:// 唤起 TrollStore 安装 IPA")
            } else {
                // 私有仓没有可匿名下载的直链，回退到分享面板交给 TrollStore
                shareItem = ShareSheetItem(url: event.localURL)
            }
        } else if event.kind == .deb {
            if settings.autoShareDeb {
                shareItem = ShareSheetItem(url: event.localURL)
            }
        }
    }
}