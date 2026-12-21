import SwiftUI
import Foundation
import UIKit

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

    var body: some View {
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
        .preferredColorScheme(settings.appearanceMode.colorScheme)
        .accentColor(GlassTheme.accent)
        .task { await auth.restoreSession() }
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