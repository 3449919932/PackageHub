import UIKit
import UniformTypeIdentifiers

/// 系统分享面板里的「PackageHub」入口：
/// 从分享内容（链接或含 GitHub 链接的文本）中提取 github.com/<owner>/<repo>，
/// 转成 packagehub://repo/<owner>/<repo> 并发给 PackageHub 主 App。
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private static let reservedOwners: Set<String> = [
        "login", "logout", "join", "signup", "signin", "settings", "notifications",
        "explore", "marketplace", "pricing", "features", "topics", "collections",
        "events", "sponsors", "search", "new", "organizations", "apps", "account",
        "contact", "about", "security", "site", "customer-stories", "enterprise",
        "team", "solutions", "resources", "github-copilot", "dashboard", "pulls",
        "issues", "codespaces", "packages", "readme", "releases", "orgs", "users"
    ]

    private let spinner = UIActivityIndicatorView(style: .medium)
    private let statusLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    private var handled = false
    private var openAttemptFinished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "正在用 PackageHub 打开…"
        statusLabel.font = .preferredFont(forTextStyle: .body)
        statusLabel.textColor = .label
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle("关闭", for: .normal)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.isHidden = true

        view.addSubview(spinner)
        view.addSubview(statusLabel)
        view.addSubview(closeButton)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -44),
            statusLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 14),
            statusLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            closeButton.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 16),
            closeButton.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !handled else { return }
        handled = true
        collectSharedText { [weak self] texts in
            self?.process(texts: texts)
        }
    }

    @objc private func closeTapped() {
        finish()
    }

    private func collectSharedText(completion: @escaping ([String]) -> Void) {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else {
            completion([])
            return
        }

        let group = DispatchGroup()
        let lock = NSLock()
        var texts: [String] = []

        func append(_ value: String?) {
            guard let value = value, !value.isEmpty else { return }
            lock.lock()
            texts.append(value)
            lock.unlock()
        }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
                    if let url = item as? URL {
                        append(url.absoluteString)
                    } else if let url = item as? NSURL {
                        append((url as URL).absoluteString)
                    } else if let string = item as? String {
                        append(string)
                    } else if let data = item as? Data, let string = String(data: data, encoding: .utf8) {
                        append(string)
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    if let string = item as? String {
                        append(string)
                    } else if let data = item as? Data, let string = String(data: data, encoding: .utf8) {
                        append(string)
                    } else if let url = item as? URL {
                        append(url.absoluteString)
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.utf8PlainText.identifier, options: nil) { item, _ in
                    if let string = item as? String {
                        append(string)
                    } else if let data = item as? Data, let string = String(data: data, encoding: .utf8) {
                        append(string)
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            lock.lock()
            let snapshot = texts
            lock.unlock()
            completion(snapshot)
        }
    }

    private func process(texts: [String]) {
        // 优先处理明确以 URL 传进来的内容，其次从文本中找第一个 GitHub 仓库链接。
        for text in texts {
            if let mapped = Self.packageHubURL(from: text) {
                deliver(mapped)
                return
            }
        }
        spinner.stopAnimating()
        statusLabel.text = "没有找到 GitHub 仓库链接"
        closeButton.isHidden = false
    }

    /// 从 URL 或整段文本里提取 github.com/<owner>/<repo> 并转换为 packagehub:// 深链。
    static func packageHubURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let pattern = #"(?:https?://)?(?:www\.)?github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = trimmed as NSString
        guard let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }

        let owner = ns.substring(with: match.range(at: 1))
        var repo = ns.substring(with: match.range(at: 2))
        while repo.hasSuffix(".") || repo.hasSuffix(",") || repo.hasSuffix(")") || repo.hasSuffix("]") {
            repo.removeLast()
        }
        if repo.lowercased().hasSuffix(".git") {
            repo = String(repo.dropLast(4))
        }
        guard isValidSegment(owner), isValidSegment(repo) else { return nil }
        guard !reservedOwners.contains(owner.lowercased()) else { return nil }
        return URL(string: "packagehub://repo/\(owner)/\(repo)")
    }

    private static func isValidSegment(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 100, value != ".", value != ".." else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._")
        return value.rangeOfCharacter(from: allowed.inverted) == nil
    }

    private func deliver(_ url: URL) {
        openAttemptFinished = false

        // 1) 先尝试扩展上下文打开（部分系统/越狱环境允许）。
        extensionContext?.open(url, completionHandler: { [weak self] success in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if success {
                    self.openAttemptFinished = true
                    self.finish()
                } else {
                    self.openViaResponderChain(url)
                }
            }
        })

        // 2) 某些系统版本不会回调 completionHandler，短暂超时后走 responder 链兜底。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self = self, !self.openAttemptFinished else { return }
            self.openViaResponderChain(url)
        }
    }

    /// 分享扩展里 UIApplication 的 openURL: 不可直接编译调用，
    /// 但可通过 responder 链找到 UIApplication 并执行 openURL:（仅自签/越狱环境使用）。
    private func openViaResponderChain(_ url: URL) {
        guard !openAttemptFinished else { return }
        openAttemptFinished = true

        let selector = Selector(("openURL:"))
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector) {
                current.perform(selector, with: url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    self?.finish()
                }
                return
            }
            responder = current.next
        }

        spinner.stopAnimating()
        statusLabel.text = "无法打开 PackageHub，请确认主 App 已安装"
        closeButton.isHidden = false
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
}