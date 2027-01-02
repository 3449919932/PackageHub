import Foundation
import Security
import CryptoKit
import UIKit
import Combine

// MARK: - Keychain

enum KeychainStore {
    private static let service = "com.packagehub.app"
    private static let account = "github_token"

    /// 保存令牌并返回是否成功。优先 SecItemUpdate 原地更新，避免先删后加失败时旧令牌也丢了。
    @discardableResult
    static func saveToken(_ token: String) -> Bool {
        guard let data = token.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }
        var addQuery = query
        for (key, value) in attributes { addQuery[key] = value }
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    static func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Hash

enum HashChecker {
    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                hasher.update(data: data)
            } else {
                break
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Logger

final class LogStore: ObservableObject {
    static let shared = LogStore()

    @Published private(set) var lines: [String] = []

    private let fileURL: URL
    private lazy var rotatedURL: URL = fileURL.appendingPathExtension("1")
    private let queue = DispatchQueue(label: "com.packagehub.log")
    private let maxLines = 1500
    /// 磁盘日志上限约 1.5 MB，超过后轮转到 app.log.1（只保留一份旧日志），避免日志无限增长。
    private let maxFileBytes = 1_500_000

    private init() {
        fileURL = CacheStore.shared.appSupport.appendingPathComponent("app.log")
        if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
            let all = text.components(separatedBy: "\n").filter { !$0.isEmpty }
            lines = Array(all.suffix(500))
        }
    }

    var exportURL: URL { fileURL }

    /// 设置页「记录运行日志」开关，默认开启。
    var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: "logging_enabled") as? Bool) ?? true
    }

    func info(_ message: String) { append("INFO", message) }
    func error(_ message: String) { append("ERR ", message) }

    private func append(_ level: String, _ message: String) {
        guard isEnabled else { return }
        let clean = LogStore.redact(message)
        queue.async { [weak self] in
            guard let self = self else { return }
            let f = DateFormatter()
            f.dateFormat = "MM-dd HH:mm:ss"
            let line = "\(f.string(from: Date())) [\(level)] \(clean)"
            let data = Data((line + "\n").utf8)
            let fm = FileManager.default
            let currentSize = (try? fm.attributesOfItem(atPath: self.fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
            if currentSize > 0 && currentSize + data.count > self.maxFileBytes {
                try? fm.removeItem(at: self.rotatedURL)
                try? fm.moveItem(at: self.fileURL, to: self.rotatedURL)
            }
            if let handle = try? FileHandle(forWritingTo: self.fileURL) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: self.fileURL, options: .atomic)
            }
            DispatchQueue.main.async {
                self.lines.append(line)
                if self.lines.count > self.maxLines {
                    self.lines.removeFirst(self.lines.count - self.maxLines)
                }
            }
        }
    }

    /// 用户主动清空日志：同时清空内存、当前 app.log 与轮转文件 app.log.1。
    func clear() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let fm = FileManager.default
            try? Data().write(to: self.fileURL, options: .atomic)
            try? fm.removeItem(at: self.rotatedURL)
            DispatchQueue.main.async {
                self.lines.removeAll()
            }
        }
    }

    static func redact(_ text: String) -> String {
        var out = text
        out = out.replacingOccurrences(of: "(?i)Bearer\\s+[A-Za-z0-9._\\-]+", with: "Bearer [REDACTED]", options: .regularExpression)
        out = out.replacingOccurrences(of: "(gh[pousr]_|github_pat_)[A-Za-z0-9_]+", with: "[REDACTED]", options: .regularExpression)
        return out
    }
}

// MARK: - Formatting

enum Fmt {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }
    static func dateTime(_ date: Date) -> String { dateTimeFormatter.string(from: date) }

    static func shortHash(_ s: String) -> String {
        s.count > 12 ? String(s.prefix(12)) + "…" : s
    }
}

// MARK: - URL Schemes / Share

enum SchemeHandler {
    static func open(_ url: URL) {
        Task { @MainActor in
            if UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
        }
    }

    static func openInSafari(_ url: URL) {
        Task { @MainActor in
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }
}