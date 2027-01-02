import Foundation
import SwiftUI

@MainActor
final class AuthManager: ObservableObject {
    @Published private(set) var token: String?
    @Published var user: GitHubUser?
    @Published var isRestoring = true
    @Published var isLoggingIn = false
    @Published var deviceInfo: DeviceCodeInfo?
    @Published var loginError: String?

    private var pollTask: Task<Void, Never>?
    private var didRestore = false

    private enum PollResult {
        case success(String)
        case pending
        case slowDown
        case failure(String)
    }

    init() {
        token = KeychainStore.readToken()
        if let data = UserDefaults.standard.data(forKey: "cached_user"),
           let u = try? JSONDecoder().decode(GitHubUser.self, from: data) {
            user = u
        }
    }

    var isLoggedIn: Bool { token != nil }

    // MARK: - Session

    func restoreSession() async {
        guard !didRestore else { return }
        didRestore = true
        defer { isRestoring = false }
        guard let t = token else { return }
        do {
            let u = try await GitHubAPI(token: t).currentUser()
            updateUser(u)
            LogStore.shared.info("令牌校验通过：\(u.login)")
        } catch APIError.unauthorized {
            LogStore.shared.error("本地令牌已失效，清除登录状态")
            clearSession(clearCache: true)
        } catch {
            LogStore.shared.error("恢复会话失败（保留离线登录状态）: \(error.localizedDescription)")
        }
    }

    /// 重新拉取 GitHub 个人资料（头像、昵称、简介、仓库/关注统计），仅更新本地缓存，失败不影响登录状态。
    func refreshProfile() async {
        guard let t = token else { return }
        do {
            let u = try await GitHubAPI(token: t).currentUser()
            updateUser(u)
            LogStore.shared.info("刷新 GitHub 资料成功: \(u.login)")
        } catch {
            LogStore.shared.error("刷新 GitHub 资料失败: \(error.localizedDescription)")
        }
    }

    private func updateUser(_ u: GitHubUser) {
        user = u
        if let data = try? JSONEncoder().encode(u) {
            UserDefaults.standard.set(data, forKey: "cached_user")
        }
    }

    // MARK: - Device Flow

    func startDeviceFlow() async {
        loginError = nil
        guard AppConfig.isClientIDConfigured else {
            loginError = "还没有配置 GitHub OAuth Client ID（OAuth App 里要勾选 Enable Device Flow）"
            return
        }
        pollTask?.cancel()
        pollTask = nil
        isLoggingIn = true
        deviceInfo = nil

        let storedID = (UserDefaults.standard.string(forKey: "oauth_client_id") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var clientID = AppConfig.gitHubClientID

        do {
            let info = try await requestDeviceCode(clientID: clientID)
            deviceInfo = info
            LogStore.shared.info("Device Flow 已启动（Client ID: \(maskedClientID(clientID))），等待浏览器授权")
            startPolling(deviceCode: info.deviceCode, interval: max(5, info.interval), clientID: clientID)
        } catch APIError.http(let status, _) where status == 404 && !storedID.isEmpty && storedID != AppConfig.defaultClientID {
            // 本机保存过自定义 Client ID，但该值已失效（被删除 / 未开启 Device Flow），自动回退到内置 OAuth App 重试
            LogStore.shared.error("设备码请求 404：本机 Client ID \(maskedClientID(clientID)) 无效，回退内置 Client ID 重试")
            UserDefaults.standard.removeObject(forKey: "oauth_client_id")
            clientID = AppConfig.defaultClientID
            do {
                let info = try await requestDeviceCode(clientID: clientID)
                deviceInfo = info
                LogStore.shared.info("Device Flow 已启动（回退内置 Client ID: \(maskedClientID(clientID))），等待浏览器授权")
                startPolling(deviceCode: info.deviceCode, interval: max(5, info.interval), clientID: clientID)
            } catch {
                failDeviceFlow(error, clientID: clientID)
            }
        } catch {
            failDeviceFlow(error, clientID: clientID)
        }
    }

    private func requestDeviceCode(clientID: String) async throws -> DeviceCodeInfo {
        guard let url = URL(string: "https://github.com/login/device/code") else { throw APIError.invalidResponse }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("PackageHub", forHTTPHeaderField: "User-Agent")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let body: [String: String] = ["client_id": clientID, "scope": AppConfig.oauthScopes]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw APIError.http(status: status, message: "申请设备码失败（Client ID: \(maskedClientID(clientID))，请检查 Client ID 以及 Enable Device Flow 是否已开启）")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(DeviceCodeInfo.self, from: data)
    }

    private func failDeviceFlow(_ error: Error, clientID: String) {
        isLoggingIn = false
        deviceInfo = nil
        loginError = "登录启动失败：\(error.localizedDescription)"
        LogStore.shared.error("Device Flow 启动失败（Client ID: \(maskedClientID(clientID))）: \(error.localizedDescription)")
    }

    private func maskedClientID(_ id: String) -> String {
        guard id.count > 10 else { return id }
        return "\(id.prefix(6))…\(id.suffix(4))"
    }

    private func startPolling(deviceCode: String, interval: Int, clientID: String) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var waitSeconds = max(5, interval)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(waitSeconds) * 1_000_000_000)
                if Task.isCancelled { return }
                guard let self = self else { return }
                // 使用本次登录申请的同一个 Client ID 轮询，避免用户中途修改设置导致 token 绑定错 Client ID。
                let result = await self.pollOnce(deviceCode: deviceCode, clientID: clientID)
                if Task.isCancelled { return }
                switch result {
                case .success(let accessToken):
                    // 取消登录后不再写入 Keychain / token，避免轮询响应和取消操作竞态。
                    guard !Task.isCancelled else { return }
                    let saved = KeychainStore.saveToken(accessToken)
                    self.token = accessToken
                    if saved {
                        LogStore.shared.info("Device Flow 授权成功，令牌已写入 Keychain")
                    } else {
                        LogStore.shared.error("Device Flow 授权成功，但令牌写入 Keychain 失败，重启后需重新登录")
                    }
                    await self.finishLogin()
                    if !saved {
                        self.loginError = "登录成功，但令牌保存失败，重启 App 后需重新登录"
                    }
                    return
                case .pending:
                    continue
                case .slowDown:
                    waitSeconds += 5
                case .failure(let message):
                    self.isLoggingIn = false
                    self.deviceInfo = nil
                    self.loginError = message
                    return
                }
            }
        }
    }

    private func pollOnce(deviceCode: String, clientID: String) async -> PollResult {
        guard let url = URL(string: "https://github.com/login/oauth/access_token") else {
            return .failure("无效的 URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "client_id": clientID,
            "device_code": deviceCode,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(status) else {
                return .failure("轮询失败（HTTP \(status)）")
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failure("轮询响应解析失败")
            }
            if let accessToken = obj["access_token"] as? String, !accessToken.isEmpty {
                return .success(accessToken)
            }
            let err = (obj["error"] as? String) ?? "unknown"
            switch err {
            case "authorization_pending":
                return .pending
            case "slow_down":
                return .slowDown
            case "expired_token":
                return .failure("验证码已过期（约 15 分钟），请重新发起登录")
            case "access_denied":
                return .failure("你已取消授权")
            default:
                let desc = (obj["error_description"] as? String) ?? err
                return .failure("授权失败：\(desc)")
            }
        } catch {
            return .failure("网络错误：\(error.localizedDescription)")
        }
    }

    private func finishLogin() async {
        pollTask = nil
        isLoggingIn = false
        deviceInfo = nil
        loginError = nil
        guard let t = token else { return }
        do {
            let u = try await GitHubAPI(token: t).currentUser()
            guard self.token == t else { return }
            updateUser(u)
        } catch {
            LogStore.shared.error("获取用户信息失败: \(error.localizedDescription)")
        }
    }

    func cancelLogin() {
        pollTask?.cancel()
        pollTask = nil
        isLoggingIn = false
        deviceInfo = nil
    }

    // MARK: - Logout

    func logout() {
        cancelLogin()
        clearSession(clearCache: true)
    }

    func handleUnauthorized() {
        LogStore.shared.error("API 返回 401，已退出登录")
        clearSession(clearCache: true)
    }

    private func clearSession(clearCache: Bool) {
        KeychainStore.deleteToken()
        token = nil
        user = nil
        UserDefaults.standard.removeObject(forKey: "cached_user")
        if clearCache {
            CacheStore.shared.clearMetadataCache()
            LogStore.shared.info("已退出登录并清空元数据缓存")
        }
    }
}
